'use strict';
// Test harness: a tiny stand-in for Supabase (Auth + PostgREST RPC) backed by a real local Postgres,
// plus a stand-in for Netlify (static files + /api functions). Test use only.
//   node fake_supabase.js <psql socket dir> <db name> <port>
const http = require('node:http'); const fs = require('node:fs'); const path = require('node:path');
const { execFileSync } = require('node:child_process'); const crypto = require('node:crypto');
const [SOCK, DB, PORT] = process.argv.slice(2);
const WEB = path.resolve(__dirname, '../..');
const SERVICE = 'sb_secret_test', ANON = 'sb_publishable_test';
let AI_LAST = null; const passwords = new Map(); const FILES = new Map(); // email -> {id, password}

function sql(q, role, sub) {
  const pre = [role ? `set role ${role};` : '', sub ? `select set_config('request.jwt.claim.sub', '${sub}', false) \\g /dev/null` : ''].join('\n');
  try {
    const out = execFileSync('psql', ['-h', SOCK, '-p', '5499', '-U', 'postgres', '-d', DB, '-qAt', '-v', 'ON_ERROR_STOP=1'], { input: pre + '\n' + q + ';\n', stdio: ['pipe', 'pipe', 'pipe'], maxBuffer: 256 * 1024 * 1024 }).toString().trim();
    return { ok: true, out };
  } catch (e) { return { ok: false, err: (e.stderr.toString().match(/ERROR:\s+(.*)/) || [, 'error'])[1] }; }
}
const lit = v => v === null || v === undefined ? 'null' : `'${String(v).replace(/'/g, "''")}'`;
function json(res, status, body) { res.writeHead(status, { 'Content-Type': 'application/json' }); res.end(JSON.stringify(body)); }
async function body(req) { let s = ''; for await (const c of req) s += c; return s ? JSON.parse(s) : {}; }
function bearer(req) { const h = req.headers.authorization || ''; return h.startsWith('Bearer ') ? h.slice(7) : (req.headers.apikey || null); }

const ARGTYPES = {}; // fn -> [[name, type]]
function argTypes(fn) {
  if (!ARGTYPES[fn]) {
    const r = sql(`select array_to_string(proargnames, ',') || '|' || pg_get_function_identity_arguments(oid) from pg_proc where proname = ${lit(fn)}`);
    const [names, sig] = r.out.split('|');
    ARGTYPES[fn] = names ? names.split(',').map((n, i) => [n, sig.split(', ')[i].split(' ').slice(1).join(' ')]) : [];
  }
  return ARGTYPES[fn];
}

async function supabase(req, res, url) {
  const p = url.pathname;
  if (p === '/auth/v1/token') {
    const b = await body(req);
    if (url.searchParams.get('grant_type') === 'password') {
      const u = passwords.get(b.email);
      if (!u || u.password !== b.password) return json(res, 400, { error_description: 'Invalid login credentials' });
      return json(res, 200, { access_token: u.id, refresh_token: 'r-' + u.id, expires_in: 3600 });
    }
    return json(res, 200, { access_token: b.refresh_token.slice(2), refresh_token: b.refresh_token, expires_in: 3600 });
  }
  if (p === '/auth/v1/logout') return json(res, 204, {});
  if (p === '/auth/v1/user') { const t = bearer(req); return [...passwords.values()].some(u => u.id === t) ? json(res, 200, { id: t }) : json(res, 401, {}); }
  if (p.startsWith('/auth/v1/admin/users')) {
    if (bearer(req) !== SERVICE) return json(res, 401, {});
    const id = p.split('/')[5];
    if (req.method === 'POST') {
      const b = await body(req);
      if (passwords.has(b.email)) return json(res, 422, { msg: 'A user with this email address has already been registered' });
      const nid = crypto.randomUUID(); passwords.set(b.email, { id: nid, password: b.password });
      sql(`insert into auth.users (id, email) values (${lit(nid)}, ${lit(b.email)})`); return json(res, 200, { id: nid });
    }
    if (req.method === 'PUT') { const b = await body(req); for (const u of passwords.values()) if (u.id === id) u.password = b.password; return json(res, 200, {}); }
    if (req.method === 'DELETE') { for (const [k, u] of passwords) if (u.id === id) passwords.delete(k); sql(`delete from auth.users where id = ${lit(id)}`); return json(res, 200, {}); }
  }
  if (/^\/storage\/v1\/object\/(pack-photos)$/.test(p) && req.method === 'DELETE') {
    const chunks = []; for await (const c of req) chunks.push(c); const b = JSON.parse(Buffer.concat(chunks).toString() || '{}');
    (b.prefixes || []).forEach(k => FILES.delete(k)); return json(res, 200, (b.prefixes || []).map(name => ({ name })));
  }
  if (p.startsWith('/storage/v1/object/sign/')) {
    const b = await body(req); const t = bearer(req);
    const ok = sql(p.endsWith('/pack-photos') ? 'select tfd_can_pack()' : 'select tfd_is_admin()', 'authenticated', t); if (!ok.ok || ok.out !== 't') return json(res, 403, { message: 'not allowed' });
    return json(res, 200, b.paths.map(x => ({ path: x, signedURL: '/object/fake/' + x + '?token=x' })));
  }
  if (p.startsWith('/storage/v1/object/fake/')) { const k = p.slice('/storage/v1/object/fake/'.length); const f = FILES.get(k); if (!f) return json(res, 404, {}); res.writeHead(200, { 'Content-Type': 'image/jpeg' }); return res.end(f); }
  if (/^\/storage\/v1\/object\/(lot-photos|show-files|pack-photos)\//.test(p) && req.method === 'POST') {
    const t = bearer(req); const ok = sql(p.includes('/pack-photos/') ? 'select tfd_can_pack()' : 'select tfd_is_admin()', 'authenticated', t);
    if (!ok.ok || ok.out !== 't') return json(res, 403, { message: 'new row violates row-level security policy' });
    const chunks = []; for await (const c of req) chunks.push(c); FILES.set(p.replace(/^\/storage\/v1\/object\/(lot-photos|show-files|pack-photos)\//, ''), Buffer.concat(chunks));
    return json(res, 200, { Key: p });
  }
  if (p === '/functions/v1/ai-lot-reader') {   // stand-in for the AI Edge Function: admin check, then canned answers by turn (no real AI call)
    const t = bearer(req); const ok = sql('select tfd_is_admin()', 'authenticated', t);
    if (!ok.ok || ok.out !== 't') return json(res, 403, { error: 'Admins only' });
    const b = await body(req); AI_LAST = b;
    const turns = b.turns || [];
    if (!turns.length || turns[turns.length - 1].role !== 'user') return json(res, 400, { error: 'Nothing to answer.' });
    // answers are CHANGES by row # (the page keeps the rows and loads spreadsheets itself)
    const texts = turns.filter(t => t.role === 'user').flatMap(t => (t.files || []).map(f => f.text || ''));
    const findRow = re => { for (const tx of texts) for (const ln of tx.split('\n')) if (re.test(ln)) return Number(ln.split(',')[0]); return null; };
    const last = turns[turns.length - 1].text || '', userTurns = turns.filter(t => t.role === 'user').length;
    const E = { reply: '', supplier: '', invoice_no: '', questions: [], set: [], add: [], remove: [], more: false };
    let out;
    const big = texts.some(tx => tx.includes('Bigbrand'));
    if (big) {   // big sheet: cost for every row in two parts, then one extra row from "the invoice"
      const nums = texts.flatMap(tx => tx.split('\n').filter(l => /Bigbrand/.test(l)).map(l => Number(l.split(',')[0])));
      if (!/Continue with the next part/.test(last)) out = { ...E, reply: 'Setting the cost: part 1 done.', set: [{ rows: nums.slice(0, Math.ceil(nums.length / 2)), field: 'category', value: 'Big Cat' }], more: true };
      else out = { ...E, reply: 'All done. Added the one item that was only on the invoice.', set: [{ rows: nums.slice(Math.ceil(nums.length / 2)), field: 'category', value: 'Big Cat' }, { rows: [999999], field: 'bin', value: 'Q-01' }, { rows: [0], field: 'subcategory', value: 'Big Sub' }],
        add: [{ brand: 'Extrabrand', upc: '555000111222', model: 'EX-1', color_code: '', color_name: '', lens_size: '', invoiced_qty: '1', received_qty: '1', unit_cost: '12.5', retail: '', bin: '', specs: '', category: '', subcategory: '', weight_oz: '', image_url: '', not_on_invoice: false, note: '' }] };
    } else {
      const r1 = findRow(/RB-T1/), r2 = findRow(/RB-T2/), r3 = findRow(/OB-9/);
      out = r1 === null ? { ...E, reply: 'I checked the rows the app loaded. Nothing to change.' } : userTurns === 1
        ? { ...E, reply: 'I read the count sheet: 3 products, 4 units. OB-9 has no cost.', questions: ['OB-9 Gold has no unit cost on the sheet.'],
            set: [{ rows: [r1], field: 'model', value: 'RB-T1' }, { rows: [r1], field: 'color_code', value: '901' }, { rows: [r1], field: 'lens_size', value: '50' }, { rows: [r1], field: 'color_name', value: 'Black' },
              { rows: [r1], field: 'bin', value: 'q-01' }, { rows: [r2], field: 'model', value: 'RB-T2' }, { rows: [r3], field: 'model', value: 'OB-9' }, { rows: [r3], field: 'color_name', value: 'Gold' }, { rows: [r3], field: 'note', value: 'no cost on the sheet' }] }
        : { ...E, reply: 'Done: OB-9 cost is now $30.00 and the supplier is Test Optics.', supplier: 'Test Optics',
            set: [{ rows: [r3], field: 'unit_cost', value: '30' }, { rows: [r3], field: 'note', value: '' }, { rows: [r3], field: 'category', value: 'AI Cat' }, { rows: [r3], field: 'weight_oz', value: '2.5' }] };
    }
    return json(res, 200, { ...out, usage: { input_tokens: 9000, output_tokens: 1500, cost_usd: 0.07 }, model: 'claude-opus-5-5', assistant_content: [{ type: 'text', text: JSON.stringify(out) }] });
  }
  if (p === '/functions/v1/ai-operator') {   // stand-in for the AI operator: admin check, then a scripted answer from the conversation (no real AI)
    const t = bearer(req); const ok = sql('select tfd_is_admin()', 'authenticated', t);
    if (!ok.ok || ok.out !== 't') return json(res, 403, { error: 'Admins only' });
    const b = await body(req); AI_LAST = b;
    const msgs = b.messages || [], lastM = msgs[msgs.length - 1];
    if (!lastM || lastM.role !== 'user') return json(res, 400, { error: 'Nothing to answer.' });
    const n = msgs.length, use = (name, input) => ({ type: 'tool_use', id: 'toolu_' + n + '_' + name, name, input });
    const say = text => ({ type: 'text', text });
    let content;
    const tr = lastM.content.find(x => x.type === 'tool_result');
    if (tr) {
      const prev = msgs[n - 2].content.find(x => x.type === 'tool_use' && x.id === tr.tool_use_id) || {};
      const res_ = String(tr.content);
      let d = null; try { d = JSON.parse(res_); } catch {}
      if (prev.name === 'tfd_stock') { const arr = Array.isArray(d) ? d : Object.values(d || {}).find(Array.isArray) || []; content = [say(`I found ${arr.length} matching SKU(s): ${arr.map(x => x.sku + ' ' + x.on_hand + ' on hand').join(', ')}.`)]; }
      else if (prev.name === 'tfd_adjust') content = [say(/^The admin clicked Cancel/.test(res_) ? 'OK, I left it as it is.' : tr.is_error ? 'That failed: ' + res_ : 'Removed 1 unit (damaged).')];
      else if (prev.name === 'tfd_lineup_options') {
        const find = (o, out = []) => { if (Array.isArray(o)) o.forEach(x => find(x, out)); else if (o && typeof o === 'object') { if (o.role === 'streamer' && o.id) out.push(o); Object.values(o).forEach(x => find(x, out)); } return out; };
        const st = find(d)[0];
        content = [say('Making the show.'), use('tfd_show_save', { p_id: null, p: { type: 'live', platform: 'whatnot', name: 'Operator test show', list_id: null, fees: null, people: [{ profile_id: st && st.id, role: 'streamer' }] }, change_summary: `Start a live Whatnot show "Operator test show" with ${st && st.name} as streamer.` })];
      }
      else if (prev.name === 'tfd_show_save') content = [say(tr.is_error ? 'That failed: ' + res_ : `Show #${res_} is live.`)];
      else if (prev.name === 'lot_load') content = [say(/#3 \(unit_cost\)/.test(res_) ? 'Row 3 has no cost; the admin said $12.' : 'Loaded.'), use('lot_edit', { set: [{ rows: [3], field: 'unit_cost', value: '12' }], supplier: 'Test Optics' })];
      else if (prev.name === 'lot_edit') content = [use('lot_create', {})];
      else if (prev.name === 'lot_create') { const id = (res_.match(/Draft lot #(\d+)/) || [])[1]; content = [say(`Draft lot #${id} is made.`), use('tfd_receipt_confirm', { p_id: Number(id), change_summary: `Confirm lot #${id}: 4 units into stock.` })]; }
      else if (prev.name === 'tfd_receipt_confirm') content = [say(tr.is_error ? 'Confirm failed: ' + res_ : 'Lot confirmed, units are in stock.')];
      else content = [say('Done.')];
    } else {
      const full = lastM.content.filter(x => x.type === 'text').map(x => x.text).join('\n'), text = full.split('\n\n[App]')[0];
      const sku = (text.match(/\b1\d{5}\b/) || [])[0];
      if (/made draft lot #(\d+)/.test(full)) content = [say('I see draft lot #' + full.match(/made draft lot #(\d+)/)[1] + ' is made.')];
      else if (/how many/i.test(text)) content = [{ type: 'thinking', thinking: '', signature: 'sig-1' }, say('Looking it up.'), use('tfd_stock', { result_filter: '7001' })];
      else if (/remove/i.test(text)) content = [use('tfd_adjust', { p_sku: sku, p_direction: 'out', p_qty: 1, p_reason: 'damaged', change_summary: `Remove 1 unit of SKU ${sku} (damaged).` })];
      else if (/show/i.test(text)) content = [use('tfd_lineup_options', {})];
      else if (/receive/i.test(text)) content = [use('lot_load', { files: [] })];
      else content = [say('| Show | Profit |\n|---|---|\n| **Test** | $1.00 |')];
    }
    return json(res, 200, { content, stop_reason: content.some(x => x.type === 'tool_use') ? 'tool_use' : 'end_turn', usage: { input_tokens: 20000, output_tokens: 300, cost_usd: 0.012 }, model: 'claude-opus-5-5' });
  }
  if (p === '/functions/v1/_last') return json(res, 200, AI_LAST);
  if (p.startsWith('/rest/v1/rpc/')) {
    const fn = p.split('/').pop(); const b = await body(req); const t = bearer(req);
    const role = t === SERVICE ? 'service_role' : t === ANON ? 'anon' : 'authenticated';
    const val = (v, ty) => v === null ? 'null' : ty.endsWith('[]') ? `(select array_agg(x) from jsonb_array_elements_text(${lit(JSON.stringify(v))}::jsonb) x)::${ty}` : `${lit(typeof v === 'object' ? JSON.stringify(v) : v)}::${ty}`;
    const args = argTypes(fn).filter(([n]) => n in b).map(([n, ty]) => `${n} => ${val(b[n], ty)}`);
    const r = sql(`select to_jsonb(${fn}(${args.join(', ')}))`, role, role === 'authenticated' ? t : null);
    return r.ok ? json(res, 200, r.out ? JSON.parse(r.out) : null) : json(res, 400, { message: r.err });
  }
  if (p === '/rest/v1/profiles') {
    if (bearer(req) !== SERVICE) return json(res, 401, {});
    const where = []; for (const [k, v] of url.searchParams) if (!['select', 'limit'].includes(k)) where.push(`${k} = ${lit(v.replace(/^eq\./, ''))}`);
    const r = sql(`select coalesce(jsonb_agg(to_jsonb(p)), '[]') from (select * from profiles ${where.length ? 'where ' + where.join(' and ') : ''} limit ${Number(url.searchParams.get('limit') || 100)}) p`);
    return json(res, 200, JSON.parse(r.out));
  }
  json(res, 404, { message: 'fake supabase: no route ' + p });
}

process.env.SUPABASE_URL = `http://localhost:${PORT}/sb`; process.env.SUPABASE_ANON_KEY = ANON; process.env.SUPABASE_SERVICE_ROLE_KEY = SERVICE;
http.createServer(async (req, res) => {
  const url = new URL(req.url, 'http://x');
  try {
    if (url.pathname.startsWith('/sb/')) { url.pathname = url.pathname.slice(3); return await supabase(req, res, url); }
    if (url.pathname.startsWith('/api/')) {   // stand-in for Netlify functions
      globalThis.Netlify = { env: { get: k => process.env[k] } };
      const mod = await import(path.join(WEB, 'netlify/functions', url.pathname.slice(5) + '.mjs'));
      const b = req.method === 'GET' ? undefined : await (async () => { let s = ''; for await (const c of req) s += c; return s; })();
      const r = await mod.default(new Request('http://x' + req.url, { method: req.method, headers: req.headers, body: b }));
      res.writeHead(r.status, { 'Content-Type': 'application/json' }); return res.end(await r.text());
    }
    const f = path.join(WEB, 'public', url.pathname === '/' ? 'index.html' : url.pathname);
    res.writeHead(200, { 'Content-Type': f.endsWith('.js') ? 'text/javascript' : f.endsWith('.css') ? 'text/css' : 'text/html' });
    res.end(fs.readFileSync(f));
  } catch (e) { json(res, 500, { error: e.message }); }
}).listen(Number(PORT), () => console.log('fake stack on ' + PORT));
